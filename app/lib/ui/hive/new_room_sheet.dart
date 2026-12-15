// 「拉一个群」: what should come of it, who joins, and where. The first agent picked works
// out the parts; the others take them.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart' show agentNewChatCwdProvider;
import '../../state/hive_state.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../workspace/workspace_switcher.dart' show showWorkspaceSheet;
import '../workspace/workspaces_page.dart' show WorkspacesPage;
import 'hive_bits.dart';

/// The room opened, once it is there; null when the person left it.
Future<String?> showNewRoomSheet(BuildContext context) =>
    showAppSheet<String>(context, isScrollControlled: true, builder: (_) => const _NewRoomSheet());

class _NewRoomSheet extends ConsumerStatefulWidget {
  const _NewRoomSheet();

  @override
  ConsumerState<_NewRoomSheet> createState() => _NewRoomSheetState();
}

class _NewRoomSheetState extends ConsumerState<_NewRoomSheet> {
  final _text = TextEditingController();

  /// Agents in the order they were picked.
  List<String>? _picked;
  int? _device;
  bool _opening = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _start(HiveSource device, List<String> agents) async {
    if (_opening) return;
    Feel.press();
    setState(() => _opening = true);
    final navigator = Navigator.of(context), cwd = ref.read(agentNewChatCwdProvider);
    String? room;
    await hiveTry(context, () async {
      room = await device.watch!.openRoom(text: _text.text.trim(), agents: agents, cwd: cwd);
    });
    if (!mounted) return;
    if (room == null) return setState(() => _opening = false);
    navigator.pop(room);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme;
    final devices = [
      for (final device in ref.watch(hiveSourcesProvider))
        if (device.watch != null && device.view.agents.isNotEmpty) device,
    ];
    // Where most can join, unless the person says otherwise.
    final index = (_device ?? devices.length - 1).clamp(0, devices.isEmpty ? 0 : devices.length - 1);
    final device = devices.isEmpty ? null : devices[index], agents = device?.view.agents ?? const [];
    final picked = [
      for (final id in _picked ?? agents.take(3).map((agent) => agent.id))
        if (agents.any((agent) => agent.id == id)) id,
    ];
    final cwd = ref.watch(agentNewChatCwdProvider),
        head = theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant);
    Widget part(String title, Widget child) => Padding(
      padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset + 4, 14, SheetTitleBar.inset + 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(title, style: head),
          child,
        ],
      ),
    );

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: 14 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetTitleBar(l10n.hiveNewRoom),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
                child: HivePane(
                  child: TextField(
                    controller: _text,
                    autofocus: true,
                    minLines: 3,
                    maxLines: 8,
                    onChanged: (_) => setState(() {}),
                    style: theme.textTheme.bodyLarge,
                    decoration: InputDecoration(
                      hintText: l10n.hiveNewRoomHint,
                      hintStyle: theme.textTheme.bodyLarge?.copyWith(color: DshColors.of(context).textTertiary),
                      contentPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                ),
              ),
              if (devices.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset + 4, 14, SheetTitleBar.inset + 4, 0),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (at, each) in devices.indexed)
                        HiveKey(
                          label: each.name,
                          on: at == index,
                          onTap: () => setState(() {
                            _device = at;
                            _picked = null;
                          }),
                        ),
                    ],
                  ),
                ),
              part(
                l10n.hiveNewRoomWho,
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final agent in agents)
                      HiveKey(
                        label: hiveAgentName(agent.id, agent.label),
                        leading: HiveMark(agent.id, name: agent.label),
                        on: picked.contains(agent.id),
                        height: 36,
                        onTap: () => setState(
                          () => _picked = picked.contains(agent.id)
                              ? [
                                  for (final id in picked)
                                    if (id != agent.id) id,
                                ]
                              : [...picked, agent.id],
                        ),
                      ),
                  ],
                ),
              ),
              part(
                l10n.hiveNewRoomWhere,
                HiveKey(
                  label: cwd == null || cwd.isEmpty ? l10n.hiveNewRoomHome : _folderName(cwd),
                  leading: const Icon(AppIcons.folder, size: 17),
                  height: 36,
                  onTap: () => showWorkspaceSheet(
                    context,
                    onManage: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const WorkspacesPage())),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: SheetTitleBar.inset),
                child: FilledButton(
                  onPressed: _text.text.trim().isEmpty || picked.isEmpty || device == null || _opening
                      ? null
                      : () => unawaited(_start(device, picked)),
                  child: Text(l10n.hiveNewRoomStart),
                ),
              ),
              if (picked.length > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                  child: Text(
                    l10n.hiveNewRoomAbout,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _folderName(String path) => path.split(RegExp(r'[/\\]')).where((part) => part.isNotEmpty).lastOrNull ?? path;
