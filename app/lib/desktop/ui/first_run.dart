// The first time the app opens on a computer: what it found here (the agents light up one
// by one, ready, wanting a sign-in, or ready to install), the code for a phone (which can
// wait), and in. Neither DSH nor an API key is asked for.
//
// ```
//   ●───○───○
//   这台电脑上的 Agent
//   ✳ Claude Code        2.1.346 · 可用       ✓
//   ◎ Codex              0.177.4 · 要登录    登录
//   A Antigravity        可以装上            安装
//                                         [下一步]
// ```

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../../state/agent_install_state.dart';
import '../../ui/chat/agent/agent_mark.dart';
import '../../ui/common/fluid_bits.dart' show DrawnCheck;
import '../../ui/common/status_dot.dart' show StatusTone;
import '../../ui/remote/agent_settings_page.dart' show AgentSettingsPage, agentBackendStatus, installAgentWithNotice;
import '../../ui/remote/agent_sign_in_page.dart' show AgentRowSpinner;
import '../../ui/theme/theme.dart';
import '../this_computer.dart';
import 'desktop_bits.dart';
import 'pair_card.dart';

class DesktopFirstRun extends ConsumerStatefulWidget {
  const DesktopFirstRun({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  ConsumerState<DesktopFirstRun> createState() => _DesktopFirstRunState();
}

class _DesktopFirstRunState extends ConsumerState<DesktopFirstRun> {
  int _step = 0;
  GatewayDevice? _phone;

  void _go(int step) => setState(() => _step = step);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    final page = switch (_step) {
      0 => _Scan(key: const ValueKey(0), onNext: () => _go(1)),
      1 => _Phone(
        key: const ValueKey(1),
        onArrived: (device) => setState(() => _phone = device),
        onNext: () => _go(2),
        phone: _phone,
      ),
      _ => _Ready(key: const ValueKey(2), phone: _phone, onStart: widget.onDone),
    };
    return Material(
      type: MaterialType.transparency,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Steps(step: _step, labels: [l10n.desktopStepComputer, l10n.desktopStepPhone, l10n.desktopStepStart]),
                const SizedBox(height: 28),
                AnimatedSwitcher(
                  duration: AppMotion.of(context, AppMotion.page),
                  switchInCurve: AppMotion.enter,
                  switchOutCurve: AppMotion.exit,
                  layoutBuilder: (current, previous) =>
                      Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween(begin: const Offset(0.04, 0), end: Offset.zero).animate(animation),
                      child: child,
                    ),
                  ),
                  child: DefaultTextStyle.merge(style: theme.textTheme.bodyMedium, child: page),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Three short lines, the one in hand drawn in, those behind filled.
class _Steps extends StatelessWidget {
  const _Steps({required this.step, required this.labels});

  final int step;
  final List<String> labels;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    return Row(
      spacing: 10,
      children: [
        for (final (i, label) in labels.indexed)
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: SizedBox(
                    height: 3,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(color: desktopWell(context)),
                        AnimatedFractionallySizedBox(
                          duration: AppMotion.of(context, AppMotion.slow),
                          curve: AppMotion.glide,
                          alignment: Alignment.centerLeft,
                          widthFactor: i <= step ? 1 : 0,
                          child: ColoredBox(color: i == step ? scheme.primary : scheme.primary.withValues(alpha: 0.4)),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: i == step ? scheme.onSurface : colors.textTertiary,
                    fontWeight: i == step ? FontWeight.w600 : null,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading({required this.title, required this.text});

  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ],
    );
  }
}

class _Scan extends ConsumerStatefulWidget {
  const _Scan({super.key, required this.onNext});

  final VoidCallback onNext;

  @override
  ConsumerState<_Scan> createState() => _ScanState();
}

class _ScanState extends ConsumerState<_Scan> {
  /// How many have lit up.
  int _lit = 0;
  Timer? _light;

  /// One after another, so the person sees each one found.
  void _lightUp(int count) {
    if (_light != null || _lit >= count) return;
    if (AppMotion.reduced(context)) {
      setState(() => _lit = count);
      return;
    }
    _light = Timer.periodic(const Duration(milliseconds: 280), (timer) {
      if (!mounted || _lit >= count) {
        timer.cancel();
        _light = null;
        return;
      }
      setState(() => _lit++);
    });
  }

  @override
  void dispose() {
    _light?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final snapshot = ref.watch(agentBackendsProvider);
    final starting = ref.watch(thisComputerProvider.select((c) => c.phase == ThisComputerPhase.starting));
    final backends = [
      for (final backend in snapshot.value?.backends ?? const <AgentBackendInfo>[])
        if (!backend.acp || backend.installed || backend.id == 'acp:agy') backend,
    ];
    if (backends.isNotEmpty) WidgetsBinding.instance.addPostFrameCallback((_) => _lightUp(backends.length));
    final looking = starting || snapshot.isLoading && backends.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(title: l10n.desktopScanTitle, text: l10n.desktopScanText),
        const SizedBox(height: 22),
        if (looking || backends.isEmpty)
          for (var i = 0; i < 3; i++) _AgentRow(backend: null, lit: false, looking: looking)
        else
          for (final (i, backend) in backends.indexed) _AgentRow(backend: backend, lit: i < _lit),
        const SizedBox(height: 28),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(onPressed: widget.onNext, child: Text(l10n.desktopNext)),
        ),
      ],
    );
  }
}

/// One agent: grey while unseen, then its mark, what it is and what it needs.
class _AgentRow extends ConsumerWidget {
  const _AgentRow({required this.backend, required this.lit, this.looking = false});

  /// Null: a place for one still being looked for.
  final AgentBackendInfo? backend;
  final bool lit;
  final bool looking;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context);
    final backend = this.backend;
    final installing = backend != null && ref.watch(agentInstallsProvider).containsKey(backend.id);
    final (tone, state) = backend == null
        ? (null, looking ? l10n.desktopScanLooking : '')
        : agentBackendStatus(l10n, backend, installing: installing);
    final installable = backend != null && !backend.installed && backend.installVersion != null;
    final signIn = backend != null && backend.installed && backend.signInMissing;
    final Widget trailing = backend == null || !lit
        ? const SizedBox.shrink()
        : installing
        ? const AgentRowSpinner()
        : installable
        ? OutlinedButton(
            style: _small(theme),
            onPressed: () => unawaited(installAgentWithNotice(context, ref, backend)),
            child: Text(l10n.agentSettingsInstall),
          )
        : signIn
        ? OutlinedButton(
            style: _small(theme),
            onPressed: () => unawaited(Navigator.of(context).push(AgentSettingsPage.route(backend.id))),
            child: Text(l10n.desktopSignIn),
          )
        : tone == StatusTone.ok
        ? DrawnCheck(size: 16, color: colors.success)
        : const SizedBox.shrink();
    final about = backend == null
        ? state
        : [?backend.version, if (installable) l10n.desktopCanInstall else state].join(' · ');
    return AnimatedOpacity(
      opacity: lit ? 1 : 0.4,
      duration: AppMotion.of(context, AppMotion.slow),
      curve: AppMotion.enter,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            AnimatedSwitcher(
              duration: AppMotion.of(context, AppMotion.standard),
              child: backend == null || !lit
                  ? Container(
                      key: const ValueKey('unseen'),
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(color: desktopWell(context), borderRadius: AppShape.radiusSm),
                    )
                  : AgentMark(key: ValueKey(backend.id), id: backend.id, label: backend.label, size: 34),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (backend == null)
                    Container(
                      width: 96,
                      height: 10,
                      margin: const EdgeInsets.symmetric(vertical: 5),
                      decoration: BoxDecoration(color: desktopWell(context), borderRadius: BorderRadius.circular(5)),
                    )
                  else
                    Text(backend.label, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w500)),
                  Text(
                    about,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppType.tabular(theme.textTheme.bodySmall!.copyWith(color: colors.textTertiary)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            AnimatedSwitcher(duration: AppMotion.of(context, AppMotion.standard), child: trailing),
          ],
        ),
      ),
    );
  }

  static ButtonStyle _small(ThemeData theme) => OutlinedButton.styleFrom(
    minimumSize: const Size(0, 32),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.compact,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    textStyle: theme.textTheme.labelMedium,
  );
}

class _Phone extends StatelessWidget {
  const _Phone({super.key, required this.onArrived, required this.onNext, required this.phone});

  final ValueChanged<GatewayDevice> onArrived;
  final VoidCallback onNext;
  final GatewayDevice? phone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(title: l10n.desktopPhoneTitle, text: l10n.desktopPairHint),
        const SizedBox(height: 26),
        Center(
          child: SizedBox(width: 236, child: PairCard(size: 236, onArrived: onArrived)),
        ),
        const SizedBox(height: 28),
        Row(
          children: [
            const Spacer(),
            if (phone == null) TextButton(onPressed: onNext, child: Text(l10n.desktopSkip)),
            const SizedBox(width: 8),
            FilledButton(onPressed: onNext, child: Text(l10n.desktopNext)),
          ],
        ),
      ],
    );
  }
}

class _Ready extends ConsumerWidget {
  const _Ready({super.key, required this.phone, required this.onStart});

  final GatewayDevice? phone;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final backends = ref.watch(agentBackendsProvider).value?.backends ?? const <AgentBackendInfo>[];
    final ready = backends.where((b) => agentBackendStatus(l10n, b).$1 == StatusTone.ok).length;
    final said = [
      if (ready > 0) l10n.desktopReadyAgents(ready),
      if (phone != null) l10n.desktopReadyPhone(phone!.name),
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(title: l10n.desktopReadyTitle, text: said.isEmpty ? l10n.desktopReadyText : said),
        const SizedBox(height: 32),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FilledButton(autofocus: true, onPressed: onStart, child: Text(l10n.desktopStart)),
        ),
      ],
    );
  }
}
