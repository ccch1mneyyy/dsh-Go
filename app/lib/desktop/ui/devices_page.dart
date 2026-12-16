// 设备: the code that pairs a phone on the left, the devices this computer knows on the
// right, live; this computer's name, renamed where it stands, and joining another
// computer by its link.
//
// ```
//   设备
//   书房电脑 ✎  · 192.168.1.8:47120
//   ╭ 连接手机              ╮   已连接的设备                          3
//   │ 用手机版 DSH Go 扫一扫 │   ╭ ▯ 小米 14     Android      ((·)) 局域网  ⊖ ╮
//   │       [ QR ]          │   │ ▭ 公司电脑    Windows       ☁ 中转     ⊖ │
//   │ 4:32 后失效    换一个  │   ╰ ▯ iPad        离线 · 3 小时前          ⊖ ╯
//   ╰ ( dshgo://…      ⧉ )  ╯   ⛓ 加入另一台电脑
// ```

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../ui/common/app_dialog.dart';
import '../../ui/common/empty_view.dart';
import '../../ui/common/expand_reveal.dart';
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

  /// The two panes together never grow wider than this.
  static const width = 1000.0;

  /// The pairing pane.
  static const pairWidth = 316.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final computer = ref.watch(thisComputerProvider), gateway = computer.gateway;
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
    final address = gateway != null && gateway.listening && gateway.addresses.isNotEmpty
        ? gateway.addresses.first
        : null;
    final pair = const _PairPane();
    final list = _DeviceList(devices: gateway?.devices ?? const []);
    return AppBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: LayoutBuilder(
          builder: (context, box) {
            final side = box.maxWidth >= 720;
            return SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: ((box.maxWidth - width) / 2).clamp(24.0, double.infinity),
                vertical: 36,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(header: true, child: Text(l10n.desktopDevices, style: theme.textTheme.headlineLarge)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      // The hover's inset hangs left, so the name stands on the title's line.
                      if (gateway != null)
                        Transform.translate(
                          offset: const Offset(-4, 0),
                          child: _ComputerName(name: gateway.name),
                        ),
                      if (address != null)
                        Flexible(
                          child: Text(
                            '·  $address',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppType.tabular(theme.textTheme.bodyMedium!.copyWith(color: colors.textTertiary)),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  _FirewallNotice(firewall: gateway?.firewall),
                  const SizedBox(height: 8),
                  if (side)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 32,
                      children: [
                        SizedBox(width: pairWidth, child: pair),
                        Expanded(child: list),
                      ],
                    )
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 32,
                      children: [
                        Center(
                          child: SizedBox(width: pairWidth, child: pair),
                        ),
                        list,
                      ],
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// This computer's name, renamed where it stands: a click, type, Enter (Esc leaves it).
class _ComputerName extends ConsumerStatefulWidget {
  const _ComputerName({required this.name});

  final String name;

  @override
  ConsumerState<_ComputerName> createState() => _ComputerNameState();
}

class _ComputerNameState extends ConsumerState<_ComputerName> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) _save();
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _edit() {
    _text.value = TextEditingValue(
      text: widget.name,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.name.length),
    );
    setState(() => _editing = true);
    _focus.requestFocus();
  }

  void _save() {
    if (!_editing) return;
    final next = _text.text.trim();
    setState(() => _editing = false);
    if (next.isNotEmpty && next != widget.name) unawaited(ref.read(thisComputerProvider.notifier).rename(next));
  }

  void _cancel() {
    if (!_editing) return;
    _text.text = widget.name;
    setState(() => _editing = false);
    _focus.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w500);
    if (_editing) {
      return SizedBox(
        width: 220,
        height: 30,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
            final composing = _text.value.composing;
            if (composing.isValid && !composing.isCollapsed) return KeyEventResult.ignored;
            _cancel();
            return KeyEventResult.handled;
          },
          child: TextField(
            controller: _text,
            focusNode: _focus,
            maxLength: 40,
            style: style,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              isDense: true,
              counterText: '',
              filled: true,
              fillColor: desktopWell(context),
              hintText: l10n.desktopComputerName,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              border: OutlineInputBorder(borderRadius: AppShape.radiusSm, borderSide: BorderSide.none),
              focusedBorder: OutlineInputBorder(
                borderRadius: AppShape.radiusSm,
                borderSide: BorderSide(color: desktopFocusRing(context), width: 1.5),
              ),
            ),
          ),
        ),
      );
    }
    return Tooltip(
      message: l10n.desktopRenameComputer,
      waitDuration: const Duration(milliseconds: 500),
      child: DesktopHover(
        onTap: _edit,
        semanticLabel: '${widget.name}，${l10n.desktopRenameComputer}',
        cursor: SystemMouseCursors.text,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 3, 6, 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Text(widget.name, style: style),
              Icon(AppIcons.rename, size: 13, color: DshColors.of(context).textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// Calm Windows Firewall notice (docs/design/desktop.md): shown only when the
/// gateway reports `missing` or `blocked`, disappears once `allowed` or `null`.
class _FirewallNotice extends ConsumerStatefulWidget {
  const _FirewallNotice({required this.firewall});

  final String? firewall;

  @override
  ConsumerState<_FirewallNotice> createState() => _FirewallNoticeState();
}

class _FirewallNoticeState extends ConsumerState<_FirewallNotice> {
  bool _allowing = false;
  WindowsFirewallResult? _feedback;
  String? _lastVisibleState;

  bool get _visible => widget.firewall == 'missing' || widget.firewall == 'blocked';

  @override
  void didUpdateWidget(_FirewallNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_visible) {
      _lastVisibleState = widget.firewall;
    } else if (_feedback != null) {
      _feedback = null;
    }
  }

  Future<void> _allow() async {
    if (_allowing) return;
    setState(() {
      _allowing = true;
      _feedback = null;
    });
    WindowsFirewallResult result;
    try {
      result = await ref.read(thisComputerProvider.notifier).allowFirewall();
    } catch (_) {
      result = const WindowsFirewallResult(outcome: WindowsFirewallOutcome.failed, code: 'failed');
    }
    if (!mounted) return;
    setState(() {
      _allowing = false;
      _feedback = result.isAllowed ? null : result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final effective = _visible ? widget.firewall! : _lastVisibleState;
    if (!_visible && effective == null) return const SizedBox.shrink();
    final blocked = effective == 'blocked';
    final title = blocked ? l10n.desktopFirewallBlockedTitle : l10n.desktopFirewallMissingTitle;
    final body = blocked ? l10n.desktopFirewallBlockedBody : l10n.desktopFirewallMissingBody;
    final actionLabel = _allowing
        ? l10n.desktopFirewallAllowing
        : blocked
        ? l10n.desktopFirewallBlockedAction
        : l10n.desktopFirewallMissingAction;
    final feedbackText = switch (_feedback?.outcome) {
      WindowsFirewallOutcome.cancelled => l10n.desktopFirewallCancelled,
      WindowsFirewallOutcome.failed || WindowsFirewallOutcome.unavailable => l10n.desktopFirewallFailed,
      _ => null,
    };
    final feedbackColor = _feedback?.outcome == WindowsFirewallOutcome.cancelled ? colors.textTertiary : colors.danger;
    final tint = blocked ? colors.warning.withValues(alpha: 0.08) : desktopWell(context);
    final border = blocked
        ? colors.warning.withValues(alpha: 0.28)
        : DshSurfaces.of(context).card.hairline;
    final iconColor = blocked ? colors.warning : theme.colorScheme.primary;
    final buttonChild = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_allowing) ...[
          const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 1.8)),
          const SizedBox(width: 8),
        ],
        Text(actionLabel),
      ],
    );
    final button = blocked
        ? FilledButton(
            key: const ValueKey('devices-firewall-allow'),
            onPressed: _allowing ? null : () => unawaited(_allow()),
            child: buttonChild,
          )
        : FilledButton.tonal(
            key: const ValueKey('devices-firewall-allow'),
            onPressed: _allowing ? null : () => unawaited(_allow()),
            child: buttonChild,
          );
    final copy = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 3),
        Text(body, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, height: 1.45)),
        if (feedbackText != null) ...[
          const SizedBox(height: 6),
          Text(
            feedbackText,
            key: const ValueKey('devices-firewall-feedback'),
            style: theme.textTheme.bodySmall?.copyWith(color: feedbackColor, height: 1.4),
          ),
        ],
      ],
    );
    return ExpandReveal(
      open: _visible,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: DecoratedBox(
          key: const ValueKey('devices-firewall-notice'),
          decoration: ShapeDecoration(
            color: tint,
            shape: RoundedSuperellipseBorder(
              borderRadius: AppShape.radiusLg,
              side: BorderSide(color: border),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final icon = Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(blocked ? AppIcons.securityWarning : AppIcons.permissions, size: 20, color: iconColor),
                );
                if (constraints.maxWidth >= 560) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      icon,
                      const SizedBox(width: 14),
                      Expanded(child: copy),
                      const SizedBox(width: 20),
                      button,
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        icon,
                        const SizedBox(width: 12),
                        Expanded(child: copy),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Padding(padding: const EdgeInsets.only(left: 32), child: button),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// A quiet pane for the code: it is the one thing on the page to act on.
class _PairPane extends StatelessWidget {
  const _PairPane();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: desktopWell(context),
        shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusLg),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.desktopPairTitle, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(
              l10n.desktopPairHint,
              style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
            ),
            const SizedBox(height: 18),
            const PairCard(size: DevicesPage.pairWidth - 40),
          ],
        ),
      ),
    );
  }
}

class _DeviceList extends ConsumerStatefulWidget {
  const _DeviceList({required this.devices});

  final List<GatewayDevice> devices;

  @override
  ConsumerState<_DeviceList> createState() => _DeviceListState();
}

class _DeviceListState extends ConsumerState<_DeviceList> {
  /// Those there when the page opened come without a movement; a new one slides in.
  late final _known = {for (final device in widget.devices) device.id};

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    // Online first, then the most recently seen.
    final sorted = [...widget.devices]
      ..sort((a, b) {
        if (a.online != b.online) return a.online ? -1 : 1;
        return (b.lastSeen ?? DateTime(0)).compareTo(a.lastSeen ?? DateTime(0));
      });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Row(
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
        ),
        const SizedBox(height: 2),
        Text(l10n.desktopDevicesKnownHint, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
        const SizedBox(height: 18),
        AnimatedSwitcher(
          duration: AppMotion.of(context, AppMotion.standard),
          child: sorted.isEmpty
              ? _NoDevices(key: const ValueKey('none'))
              : ListPageCard(
                  key: const ValueKey('list'),
                  margin: EdgeInsets.zero,
                  children: [
                    for (final device in sorted)
                      _Arrive(
                        key: ValueKey(device.id),
                        fresh: _known.add(device.id),
                        child: _DeviceRow(device: device),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 10),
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
      validate: (text) => text.isEmpty ? l10n.desktopJoinHint : null,
    );
    if (link == null || link.trim().isEmpty) return;
    try {
      await ref.read(thisComputerProvider.notifier).join(link.trim());
    } catch (_) {
      messenger?.showSnackBar(SnackBar(content: Text(l10n.desktopJoinFailed)));
    }
  }
}

/// Nobody yet: as tall as the code beside it, pointing at it.
class _NoDevices extends StatelessWidget {
  const _NoDevices({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    return Container(
      height: 378,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(
          borderRadius: AppShape.radiusLg,
          side: BorderSide(color: DshSurfaces.of(context).card.hairline),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 10,
            children: [
              Icon(AppIcons.thisPhone, size: 26, color: colors.textTertiary),
              Icon(AppIcons.pathLan, size: 16, color: colors.textTertiary.withValues(alpha: 0.6)),
              Icon(AppIcons.computer, size: 28, color: colors.textTertiary),
            ],
          ),
          const SizedBox(height: 16),
          Text(l10n.desktopDevicesNone, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(l10n.desktopDevicesNoneHint, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
        ],
      ),
    );
  }
}

/// A row that was not there opens its place and fades in.
class _Arrive extends StatefulWidget {
  const _Arrive({super.key, required this.fresh, required this.child});

  final bool fresh;
  final Widget child;

  @override
  State<_Arrive> createState() => _ArriveState();
}

class _ArriveState extends State<_Arrive> with SingleTickerProviderStateMixin {
  late final AnimationController _in = AnimationController(vsync: this, value: widget.fresh ? 0 : 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_in.value < 1 && !_in.isAnimating) {
      _in.animateTo(1, duration: AppMotion.of(context, AppMotion.emphasized), curve: AppMotion.glide);
    }
  }

  @override
  void dispose() {
    _in.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizeTransition(
    sizeFactor: _in,
    alignment: Alignment.topCenter,
    child: FadeTransition(opacity: _in, child: widget.child),
  );
}

class _DeviceRow extends ConsumerWidget {
  const _DeviceRow({required this.device});

  final GatewayDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final about = device.online
        ? (device.platform.isEmpty ? l10n.desktopOnline : _platformName(device.platform))
        : device.lastSeen == null
        ? l10n.desktopAway
        : l10n.desktopAwaySince(
            hiveAgo(l10n, device.lastSeen!.millisecondsSinceEpoch, pairClock().millisecondsSinceEpoch),
          );
    final path = device.online ? device.path : null;
    void menu() => unawaited(_remove(context, ref));
    return Semantics(
      onLongPress: menu,
      child: ListPageRow(
        leading: _DeviceGlyph(device: device),
        title: device.name,
        subtitle: about,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // How it is reached: a small mark and its word.
            if (path != null) ...[
              Icon(
                switch (path) {
                  GatewayPath.lan => AppIcons.pathLan,
                  GatewayPath.p2p => AppIcons.pathDirect,
                  GatewayPath.relay => AppIcons.pathRelay,
                },
                size: 13,
                color: colors.textTertiary,
              ),
              const SizedBox(width: 5),
              Text(switch (path) {
                GatewayPath.lan => l10n.desktopPathLan,
                GatewayPath.p2p => l10n.desktopPathP2p,
                GatewayPath.relay => l10n.desktopPathRelay,
              }, style: theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary)),
              const SizedBox(width: 12),
            ],
            DesktopKey(icon: AppIcons.remove, tooltip: l10n.desktopRemove, onPressed: menu),
          ],
        ),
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
