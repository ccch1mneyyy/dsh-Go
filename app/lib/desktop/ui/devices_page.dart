// 设备: the code that pairs a phone on the left, the devices this computer knows on the
// right, live; this computer's name, and joining another computer by its link.
//
// ```
//   设备
//   书房电脑 · 192.168.1.8:47120                                        ✎
//   ╭ 连接手机            ╮   已连接的设备
//   │ 用手机版 DSH Go 扫一扫│   ╭ ▯ 小米 14          局域网 · 在线    ⋯ ╮
//   │   [ QR ]            │   │ ▭ 公司电脑         中转 · 在线        │
//   │ 4:32 后失效  换一个  │   ╰ ▯ iPad            离线 · 3 小时前     ╯
//   ╰ ( dshgo://… ⧉ )     ╯   ⛓ 加入另一台电脑
// ```

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../ui/common/app_dialog.dart';
import '../../ui/common/empty_view.dart';
import '../../ui/common/list_page_row.dart';
import '../../ui/common/status_dot.dart';
import '../../ui/hive/hive_bits.dart' show hiveAgo;
import '../../ui/shell/page_frame.dart';
import '../../ui/theme/app_icons.dart';
import '../../ui/theme/theme.dart';
import '../../ui/workspace/text_prompt.dart';
import '../this_computer.dart';
import 'desktop_bits.dart';
import 'pair_card.dart';

class DevicesPage extends ConsumerWidget {
  const DevicesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final computer = ref.watch(thisComputerProvider), gateway = computer.gateway;
    final where = [
      ?gateway?.name,
      if (gateway != null && gateway.listening && gateway.addresses.isNotEmpty) gateway.addresses.first,
    ].join(' · ');
    if (computer.phase == ThisComputerPhase.failed) {
      return AppPage.list(
        title: l10n.desktopDevices,
        children: [
          EmptyView(
            icon: AppIcons.offline,
            title: l10n.desktopFailed,
            message: l10n.desktopFailedText,
            actionLabel: l10n.commonRetry,
            onAction: () => ref.read(thisComputerProvider.notifier).retry(),
          ),
        ],
      );
    }
    return AppPage(
      title: l10n.desktopDevices,
      subtitle: where.isEmpty ? null : Text(where, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        if (gateway != null)
          GlassIconButton(
            icon: AppIcons.rename,
            tooltip: l10n.desktopRenameComputer,
            onPressed: () => unawaited(_rename(context, ref, gateway.name)),
          ),
      ],
      slivers: [
        SliverToBoxAdapter(
          child: LayoutBuilder(
            builder: (context, box) {
              final pair = _PairPane(key: const ValueKey('pair'));
              final list = _DeviceList(devices: gateway?.devices ?? const []);
              if (box.maxWidth < 600) return Column(spacing: 28, children: [pair, list]);
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 28,
                  children: [
                    SizedBox(width: 268, child: pair),
                    Expanded(child: list),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  static Future<void> _rename(BuildContext context, WidgetRef ref, String name) async {
    final next = await showTextPrompt(
      context,
      title: context.l10n.desktopRenameComputer,
      initial: name,
      hint: context.l10n.desktopComputerName,
      maxLength: 40,
    );
    if (next == null || next.trim().isEmpty || next.trim() == name) return;
    await ref.read(thisComputerProvider.notifier).rename(next.trim());
  }
}

class _PairPane extends StatelessWidget {
  const _PairPane({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.desktopPairTitle, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 2),
        Text(
          l10n.desktopPairHint,
          style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
        ),
        const SizedBox(height: 16),
        const PairCard(size: 236),
      ],
    );
  }
}

class _DeviceList extends ConsumerWidget {
  const _DeviceList({required this.devices});

  final List<GatewayDevice> devices;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    // Online first, then the most recently seen.
    final sorted = [...devices]
      ..sort((a, b) {
        if (a.online != b.online) return a.online ? -1 : 1;
        return (b.lastSeen ?? DateTime(0)).compareTo(a.lastSeen ?? DateTime(0));
      });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.desktopDevicesKnown,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (sorted.isNotEmpty)
              Text(
                '${sorted.length}',
                style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: colors.textTertiary)),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(l10n.desktopDevicesKnownHint, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
        const SizedBox(height: 16),
        if (sorted.isEmpty)
          Container(
            height: 168,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: desktopWell(context), borderRadius: AppShape.radiusLg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(AppIcons.thisPhone, size: 26, color: colors.textTertiary),
                const SizedBox(height: 10),
                Text(l10n.desktopDevicesNone, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 2),
                Text(
                  l10n.desktopDevicesNoneHint,
                  style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
                ),
              ],
            ),
          )
        else
          ListPageCard(
            margin: EdgeInsets.zero,
            children: [for (final device in sorted) _DeviceRow(key: ValueKey(device.id), device: device)],
          ),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => unawaited(_join(context, ref)),
            icon: const Icon(AppIcons.link, size: 16),
            label: Text(l10n.desktopJoin),
          ),
        ),
      ],
    );
  }

  static Future<void> _join(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n, messenger = ScaffoldMessenger.maybeOf(context);
    final link = await showTextPrompt(
      context,
      title: l10n.desktopJoin,
      hint: l10n.desktopJoinHint,
      confirm: l10n.desktopJoinAction,
      mono: true,
    );
    if (link == null || link.trim().isEmpty) return;
    try {
      await ref.read(thisComputerProvider.notifier).join(link.trim());
    } catch (_) {
      messenger?.showSnackBar(SnackBar(content: Text(l10n.desktopJoinFailed)));
    }
  }
}

class _DeviceRow extends ConsumerWidget {
  const _DeviceRow({super.key, required this.device});

  final GatewayDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final how = device.online
        ? [
            if (device.platform.isNotEmpty) _platformName(device.platform),
            switch (device.path) {
              GatewayPath.lan => l10n.desktopPathLan,
              GatewayPath.p2p => l10n.desktopPathP2p,
              GatewayPath.relay => l10n.desktopPathRelay,
              null => l10n.desktopOnline,
            },
          ].join(' · ')
        : device.lastSeen == null
        ? l10n.desktopAway
        : l10n.desktopAwaySince(
            hiveAgo(l10n, device.lastSeen!.millisecondsSinceEpoch, pairClock().millisecondsSinceEpoch),
          );
    void menu() => unawaited(_remove(context, ref));
    return Semantics(
      onLongPress: menu,
      child: ListPageRow(
        leading: _DeviceGlyph(device: device),
        title: device.name,
        subtitle: how,
        trailing: DesktopKey(icon: AppIcons.remove, tooltip: l10n.desktopRemove, onPressed: menu),
      ),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    final sure = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.desktopRemoveAsk(device.name)),
        content: Text(l10n.desktopRemoveText),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.commonCancel)),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: DshColors.of(dialog).danger),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.desktopRemove),
          ),
        ],
      ),
    );
    if (sure == true) await ref.read(thisComputerProvider.notifier).remove(device.id);
  }

  static String _platformName(String platform) => switch (platform) {
    'android' => 'Android',
    'ios' => 'iOS',
    'ohos' => 'HarmonyOS',
    'windows' => 'Windows',
    'macos' => 'macOS',
    'linux' => 'Linux',
    _ => platform,
  };
}

/// A phone or a computer, with a dot that says whether it is here now.
class _DeviceGlyph extends StatelessWidget {
  const _DeviceGlyph({required this.device});

  final GatewayDevice device;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 32,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Center(
            child: Icon(
              device.computer ? AppIcons.computer : AppIcons.thisPhone,
              size: 20,
              color: device.online ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
          Positioned(
            right: 2,
            bottom: 3,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: scheme.surface, width: 1.5),
              ),
              child: AnimatedSwitcher(
                duration: AppMotion.of(context, AppMotion.standard),
                child: StatusDot(
                  key: ValueKey(device.online),
                  tone: device.online ? StatusTone.ok : StatusTone.idle,
                  size: 7,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
