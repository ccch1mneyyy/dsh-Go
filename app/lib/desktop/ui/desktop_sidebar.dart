// The desktop window's left column: where to go, the conversations, and this computer.
// Folded to 68 it keeps the icons where they were and lets the words go.
//
// ```
//   ▢ 对话                          ▢
//   ⬡ 蜂巢               1          ⬡
//   ▭ 设备               2          ▭
//   ◎ Agent                         ◎
//
//   最近                  ⋯  ✎      ✎
//   [全部] [运行中] [待确认]
//   今天
//     修复登录重复提交      ●
//     给设置页加深色模式
//   …
//   ● 书房电脑               ⚙      ●
//     2 台设备在线                   ⚙
// ```

import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/drawer_view_state.dart';
import '../../state/hive_state.dart';
import '../../state/workspaces_state.dart';
import '../../ui/common/scroll_edge_fade.dart';
import '../../ui/common/status_dot.dart';
import '../../ui/shell/drawer/drawer_actions.dart' show openDrawerViewOptions;
import '../../ui/shell/drawer/drawer_filter_bar.dart';
import '../../ui/shell/sessions_drawer.dart';
import '../../ui/theme/app_icons.dart';
import '../../ui/theme/theme.dart';
import '../../ui/workspace/workspace_switcher.dart';
import '../this_computer.dart';
import 'desktop_bits.dart';
import 'desktop_layout_state.dart';
import 'desktop_title_bar.dart';

class DesktopSidebar extends ConsumerWidget {
  const DesktopSidebar({
    super.key,
    required this.fold,
    required this.openWidth,
    required this.section,
    required this.onSection,
    required this.onNewChat,
    required this.onChatShown,
    required this.onSettings,
    required this.onManageWorkspaces,
  });

  /// 0 open, 1 folded; anything between while it moves.
  final double fold;

  /// Its width unfolded: what the list is laid out for while it folds.
  final double openWidth;
  final DesktopSection section;
  final ValueChanged<DesktopSection> onSection;
  final VoidCallback onNewChat;

  /// A conversation was picked in the list.
  final VoidCallback onChatShown;
  final VoidCallback onSettings;
  final VoidCallback onManageWorkspaces;

  /// Every icon in the column stands on this line, folded or not.
  static const iconCentre = DesktopTitleBar.foldKeyCentre;

  /// Rows and highlights keep this far from either side.
  static const edge = 10.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final words = (1 - fold * 1.8).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 4),
        _Nav(section: section, onSection: onSection, words: words),
        const SizedBox(height: 18),
        Expanded(
          child: Stack(
            children: [
              if (words > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: fold > 0,
                    child: Opacity(
                      opacity: words,
                      // Laid out at its open width while the column narrows: nothing reflows.
                      child: ClipRect(
                        child: OverflowBox(
                          alignment: Alignment.topLeft,
                          minWidth: openWidth,
                          maxWidth: openWidth,
                          child: _Chats(
                            onNewChat: onNewChat,
                            onChatShown: onChatShown,
                            onManageWorkspaces: onManageWorkspaces,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (fold > 0.5)
                Positioned(
                  top: 0,
                  left: iconCentre - DesktopKey.defaultSize / 2,
                  child: Opacity(
                    opacity: ((fold - 0.5) * 2).clamp(0.0, 1.0),
                    child: DesktopKey(icon: AppIcons.newChat, tooltip: l10n.commonNewChat, onPressed: onNewChat),
                  ),
                ),
            ],
          ),
        ),
        _Foot(words: words, onDevices: () => onSection(DesktopSection.devices), onSettings: onSettings),
      ],
    );
  }
}

/// The four places, the highlight gliding to the one in front.
class _Nav extends ConsumerWidget {
  const _Nav({required this.section, required this.onSection, required this.words});

  final DesktopSection section;
  final ValueChanged<DesktopSection> onSection;
  final double words;

  static const _row = 36.0;
  static const _gap = 2.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final hive = ref.watch(hiveProvider);
    final waiting = hive.rooms.where((room) => room.question != null).length;
    final online = ref.watch(thisComputerProvider.select((c) => c.gateway?.devices.where((d) => d.online).length)) ?? 0;
    final items = [
      (DesktopSection.chat, AppIcons.conversations, l10n.desktopChats, null),
      (DesktopSection.hive, AppIcons.hive, l10n.hiveTitle, waiting > 0 ? '$waiting' : null),
      (DesktopSection.devices, AppIcons.computer, l10n.desktopDevices, online > 0 ? '$online' : null),
      (DesktopSection.agents, AppIcons.subagents, l10n.desktopAgents, null),
    ];
    final index = items.indexWhere((item) => item.$1 == section);
    return SizedBox(
      height: items.length * (_row + _gap) - _gap,
      child: Stack(
        children: [
          AnimatedPositioned(
            duration: AppMotion.of(context, AppMotion.emphasized),
            curve: AppMotion.glide,
            top: index * (_row + _gap),
            left: DesktopSidebar.edge,
            right: DesktopSidebar.edge,
            height: _row,
            child: DecoratedBox(
              decoration: BoxDecoration(color: sessionSelectionColor(context), borderRadius: AppShape.radiusSm),
            ),
          ),
          for (final (i, (place, icon, label, count)) in items.indexed)
            Positioned(
              top: i * (_row + _gap),
              left: DesktopSidebar.edge,
              right: DesktopSidebar.edge,
              height: _row,
              child: _NavRow(
                icon: icon,
                label: label,
                count: count,
                keys: commandKeys('${i + 1}'),
                selected: place == section,
                words: words,
                onTap: () => onSection(place),
              ),
            ),
        ],
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  const _NavRow({
    required this.icon,
    required this.label,
    required this.count,
    required this.keys,
    required this.selected,
    required this.words,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String? count;
  final String keys;
  final bool selected;
  final double words;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = DshColors.of(context);
    final iconLeft = DesktopSidebar.iconCentre - DesktopSidebar.edge - 9;
    final row = DesktopHover(
      onTap: onTap,
      selected: selected,
      semanticLabel: label,
      child: Stack(
        children: [
          Positioned(
            left: iconLeft,
            top: 0,
            bottom: 0,
            child: Icon(icon, size: 18, color: selected ? theme.colorScheme.onSurface : colors.textTertiary),
          ),
          if (words > 0)
            Positioned(
              left: iconLeft + 18 + 12,
              right: 10,
              top: 0,
              bottom: 0,
              child: Opacity(
                opacity: words,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        softWrap: false,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                          color: selected ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (count case final count?)
                      Text(
                        count,
                        style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary)),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    return Tooltip(
      message: words < 0.5 ? '$label  $keys' : '',
      waitDuration: const Duration(milliseconds: 400),
      preferBelow: false,
      child: row,
    );
  }
}

/// The drawer's list and filters, under a line with the workspace and new chat.
class _Chats extends ConsumerWidget {
  const _Chats({required this.onNewChat, required this.onChatShown, required this.onManageWorkspaces});

  final VoidCallback onNewChat;
  final VoidCallback onChatShown;
  final VoidCallback onManageWorkspaces;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final switcher =
        ref.watch(workspacesProvider.select((s) => s.ready)) || ref.watch(drawerScopeProvider)?.readOnly == true;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: DesktopSidebar.edge),
            child: Row(
              children: [
                Expanded(
                  child: switcher
                      ? WorkspaceSwitcher(onManage: onManageWorkspaces)
                      : Padding(
                          padding: const EdgeInsets.only(left: 20),
                          child: Text(
                            l10n.desktopRecent,
                            style: theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary),
                          ),
                        ),
                ),
                DesktopKey(
                  icon: AppIcons.more,
                  tooltip: l10n.shellChatList,
                  onPressed: () => openDrawerViewOptions(context, ref),
                ),
                const SizedBox(width: 2),
                DesktopKey(
                  icon: AppIcons.newChat,
                  tooltip: '${l10n.commonNewChat}  ${commandKeys('N')}',
                  onPressed: onNewChat,
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          const DrawerFilterBar(),
          const SizedBox(height: 2),
          Expanded(
            child: ScrollEdgeFade(child: DrawerSessionList(onClose: onChatShown)),
          ),
        ],
      ),
    );
  }
}

/// This computer: whether its host runs and who is connected; opens 设备.
class _Foot extends ConsumerWidget {
  const _Foot({required this.words, required this.onDevices, required this.onSettings});

  final double words;
  final VoidCallback onDevices;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final computer = ref.watch(thisComputerProvider), gateway = computer.gateway;
    final online = gateway?.devices.where((d) => d.online).length ?? 0;
    final (tone, line) = switch (computer.phase) {
      ThisComputerPhase.starting => (StatusTone.busy, l10n.desktopStarting),
      ThisComputerPhase.failed => (StatusTone.error, l10n.desktopFailed),
      ThisComputerPhase.ready => (
        online > 0 ? StatusTone.ok : StatusTone.idle,
        online > 0 ? l10n.desktopDevicesOnline(online) : l10n.desktopNoDeviceOnline,
      ),
    };
    final name = gateway?.name.isNotEmpty == true ? gateway!.name : l10n.desktopThisComputer;
    final dotLeft = DesktopSidebar.iconCentre - DesktopSidebar.edge - 4;
    final open = words > 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(DesktopSidebar.edge, 6, DesktopSidebar.edge, 10),
      child: SizedBox(
        height: lerpDouble(44, 44 + 4 + DesktopKey.defaultSize, 1 - words)!,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              right: open ? DesktopKey.defaultSize + 4 : 0,
              top: 0,
              height: 44,
              child: Tooltip(
                message: open ? '' : '$name · $line',
                child: DesktopHover(
                  onTap: onDevices,
                  semanticLabel: '$name，$line',
                  child: Stack(
                    children: [
                      Positioned(
                        left: dotLeft,
                        top: 18,
                        child: StatusDot(tone: tone),
                      ),
                      if (open)
                        Positioned(
                          left: dotLeft + 8 + 15,
                          right: 8,
                          top: 0,
                          bottom: 0,
                          child: Opacity(
                            opacity: words,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                                ),
                                Text(
                                  line,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppType.tabular(
                                    theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            // Beside the name unfolded, under the dot folded.
            Positioned(
              left: open ? null : DesktopSidebar.iconCentre - DesktopSidebar.edge - DesktopKey.defaultSize / 2,
              right: open ? 0 : null,
              top: open ? (44 - DesktopKey.defaultSize) / 2 : 44 + 4,
              child: DesktopKey(
                icon: AppIcons.settings,
                tooltip: '${l10n.commonSettings}  ${commandKeys(',')}',
                onPressed: onSettings,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
