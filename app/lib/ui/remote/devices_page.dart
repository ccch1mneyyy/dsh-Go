import 'dart:async';

import 'package:dsh_client/dsh_client.dart'
    show
        DeviceHubApi,
        DeviceHubList,
        DeviceInfo,
        DeviceLogoutCompleted,
        DeviceLogoutFailed,
        DeviceLogoutRejected,
        DshClient;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/connection_state.dart' show hostNameProvider;
import '../../state/device_hub_state.dart';
import '../../state/hosts_state.dart';
import '../../state/read_list_identity.dart';
import '../../themes/semantic_colors.dart';
import '../common/app_dialog.dart';
import '../forum/forum_widgets.dart' show forumAgo;
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';

/// Devices signed in to the active host, and a way to sign one out.
class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({super.key});

  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  Timer? _poll;
  final _signingOut = <String>{};

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  /// Re-reads at the Host's own interval while the page is open.
  void _schedule(DeviceHubList list) {
    _poll?.cancel();
    final ms = list.pollIntervalMs.clamp(5000, 10 * 60 * 1000);
    _poll = Timer(Duration(milliseconds: ms), () {
      if (mounted) ref.invalidate(deviceHubProvider);
    });
  }

  Future<void> _signOut(DshClient client, DeviceInfo device) async {
    final l10n = context.l10n;
    final name = deviceName(l10n, device);
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.devicesSignOutTitle(name)),
        content: Text(l10n.devicesSignOutBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(l10n.devicesSignOut)),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _signingOut.add(device.id));
    String message;
    try {
      message = switch (await client.requestDeviceLogout(device.id)) {
        DeviceLogoutCompleted() => l10n.devicesSignedOut(name),
        DeviceLogoutFailed() => l10n.devicesSignOutUnconfirmed(name),
        DeviceLogoutRejected(:final reason) => switch (reason) {
          'not-found' => l10n.devicesSignOutNotFound,
          'in-progress' => l10n.devicesSignOutInProgress,
          _ => l10n.devicesSignOutUnsupported,
        },
      };
    } catch (_) {
      message = l10n.devicesSignOutFailed;
    }
    if (!mounted) return;
    setState(() => _signingOut.remove(device.id));
    // A failed issuer may have revoked part of it already: re-read, never guess.
    ref.invalidate(deviceHubProvider);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    ref.listen(deviceHubProvider, (_, next) {
      final list = next.value;
      if (list != null && !next.isLoading) _schedule(list);
    });
    final async = ref.watch(deviceHubProvider);
    final client = ref.watch(readListLiveConnectionProvider)?.client;
    final list = async.value;
    final selected = ref.watch(activeHostProvider);
    final devices = [...?list?.devices];
    if (list != null) devices.sort((a, b) => _compare(list, a, b));
    return AppPage.list(
      title: l10n.devicesTitle,
      subtitle: Text(l10n.devicesHint),
      children: [
        if (async.isLoading && list == null) const LinearProgressIndicator(),
        if (async.hasError && list == null)
          ListTile(
            title: Text(l10n.devicesLoadFailed),
            trailing: TextButton(onPressed: () => ref.invalidate(deviceHubProvider), child: Text(l10n.commonRetry)),
          ),
        if (!async.isLoading && !async.hasError && list == null) ListTile(title: Text(l10n.devicesUnavailable)),
        if (list != null)
          SettingsSection(
            title: ref.watch(hostNameProvider(selected)) ?? l10n.commonRemoteHost,
            children: [
              for (final device in devices)
                _DeviceRow(
                  device: device,
                  current: device.id == list.currentDeviceId,
                  busy: _signingOut.contains(device.id),
                  onSignOut: client == null ? null : () => unawaited(_signOut(client, device)),
                ),
            ],
          ),
      ],
    );
  }

  /// This device first, then the ones online, then the most recent sign-in.
  static int _compare(DeviceHubList list, DeviceInfo a, DeviceInfo b) {
    int rank(DeviceInfo d) => d.id == list.currentDeviceId
        ? 0
        : d.live
        ? 1
        : 2;
    final byRank = rank(a).compareTo(rank(b));
    return byRank != 0 ? byRank : (b.lastLoginAt ?? 0).compareTo(a.lastLoginAt ?? 0);
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({required this.device, required this.current, required this.busy, required this.onSignOut});

  final DeviceInfo device;
  final bool current;
  final bool busy;
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final dsh = DshColors.of(context);
    final login = device.lastLoginAt;
    final details = [
      ?_platform(device),
      if (device.model != null) ?_browserName(device),
      if (current)
        l10n.devicesThisDevice
      else if (device.live)
        l10n.devicesOnline
      else if (login != null)
        l10n.devicesLastSignIn(forumAgo(DateTime.fromMillisecondsSinceEpoch(login))),
    ];
    return ListTile(
      leading: Icon(_icon(device.kind), color: device.live || current ? null : dsh.textTertiary),
      title: Text(deviceName(l10n, device), overflow: TextOverflow.ellipsis),
      subtitle: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: details.join(' · ')),
            if (!device.secure)
              TextSpan(
                text: ' · ${l10n.devicesInsecure}',
                style: TextStyle(color: dsh.warning),
              ),
          ],
        ),
      ),
      trailing: current
          ? null
          : busy
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : IconButton(icon: const Icon(AppIcons.logout), tooltip: l10n.devicesSignOut, onPressed: onSignOut),
    );
  }

  static String? _platform(DeviceInfo device) {
    final platform = device.platform;
    if (platform == null) return null;
    final version = device.platformVersion;
    return version == null ? platform : '$platform $version';
  }

  static IconData _icon(String kind) => switch (kind) {
    'phone' => AppIcons.thisPhone,
    'desktop' => AppIcons.computer,
    'browser' => AppIcons.browser,
    _ => AppIcons.remoteHosts,
  };
}

/// What the person would call the device: its model, else its browser, else
/// what kind of device it is.
String deviceName(L10n l10n, DeviceInfo device) =>
    device.model ??
    _browserName(device) ??
    switch (device.kind) {
      'phone' => l10n.devicesKindPhone,
      'desktop' => l10n.devicesKindDesktop,
      'browser' => l10n.devicesKindBrowser,
      _ => l10n.devicesKindOther,
    };

String? _browserName(DeviceInfo device) {
  final browser = device.browser;
  if (browser == null) return null;
  final version = browser.version;
  return version == null ? browser.name : '${browser.name} $version';
}
