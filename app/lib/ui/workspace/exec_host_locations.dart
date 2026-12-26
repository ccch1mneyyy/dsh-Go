import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart';
import '../../state/exec_host_state.dart';
import '../common/app_sheet.dart';
import '../common/brief_notice.dart';
import '../common/list_page_row.dart';
import '../common/sheet_title_bar.dart';
import '../session/exec_host_sheet.dart';
import '../theme/app_icons.dart';

final _hosts = StreamProvider.autoDispose<List<ExecHostInfo>>((ref) {
  final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
  return client?.watchExecHosts() ?? const Stream.empty();
});

/// Offered only when registering a workspace. A plain directory picker must
/// never hand a local stand-in directory to other features.
class ExecHostLocations extends ConsumerWidget {
  const ExecHostLocations({super.key, required this.onChosen});

  final ValueChanged<String> onChosen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hosts = ref.watch(_hosts).value;
    final client = ref.watch(activeConnectionProvider).value?.client;
    if (hosts == null || hosts.isEmpty || client == null) return const SizedBox.shrink();
    return SheetGroup(
      title: context.l10n.workspaceExecHosts,
      margin: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 12),
      children: [
        for (final host in hosts)
          ListPageRow(
            icon: AppIcons.terminal,
            title: host.displayName,
            subtitle: context.l10n.workspaceExecHostHint,
            subtitleMaxLines: 2,
            onTap: () async {
              final path = await showAppSheet<String>(
                context,
                heightFactor: 0.75,
                builder: (_) => _RemoteDirectory(host: host, client: client),
              );
              if (path != null && context.mounted && ref.read(activeConnectionProvider).value?.client == client) {
                onChosen(path);
              }
            },
          ),
      ],
    );
  }
}

class _RemoteDirectory extends ConsumerStatefulWidget {
  const _RemoteDirectory({required this.host, required this.client});

  final ExecHostInfo host;
  final DshClient client;

  @override
  ConsumerState<_RemoteDirectory> createState() => _RemoteDirectoryState();
}

class _RemoteDirectoryState extends ConsumerState<_RemoteDirectory> {
  bool _busy = false;

  Future<void> _choose(String cwd) async {
    setState(() => _busy = true);
    try {
      final path = await widget.client.createExecHostWorkspace(widget.host.handle, cwd);
      if (mounted) Navigator.pop(context, path);
    } catch (error) {
      if (!mounted) return;
      final problem = execHostProblem(error);
      ScaffoldMessenger.maybeOf(context)?.showBriefNotice(
        problem == ExecHostProblem.other
            ? context.l10n.remoteWorkspaceErrAdd
            : execHostProblemText(context.l10n, problem),
      );
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final connected = ref.watch(activeConnectionProvider.select((c) => c.value?.client)) == widget.client;
    return Column(
      children: [
        SheetTitleBar(widget.host.displayName),
        Expanded(
          child: connected
              ? ExecHostFolders(
                  host: widget.host,
                  start: null,
                  connect: true,
                  busy: _busy,
                  onBack: () => Navigator.pop(context),
                  onChoose: _choose,
                )
              : Center(child: Text(context.l10n.commonEngineUnreachable)),
        ),
      ],
    );
  }
}
