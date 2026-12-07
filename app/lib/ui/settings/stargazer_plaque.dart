// About-page Whale Island ("鲸屿") miniature diorama card, collector metallic
// plaque pill, and deep-sea keepsake medallion.
//
// Resting About-page rendering is 100% static (cached 3D WebP/PNG snapshot or
// lightweight pure-Flutter miniature art) with zero resident WebView or WebGL.
// Tapping enters the on-demand 360° `WhaleIslandStageSheet`.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/easter_egg_state.dart';
import '../../state/stargazer_verify_state.dart';
import '../../state/workshop_account_state.dart';
import '../../whale_island/whale_island_client.dart' show WhaleIslandClaimError;
import '../../whale_island/whale_island_dna.dart';
import '../../whale_island/whale_island_preview_cache.dart';
import '../../whale_island/whale_island_stage_sheet.dart';
import '../star/star_prompt_dialog.dart' show openStarProject;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../workshop/workshop_sign_in.dart' show showGitHubSignInSheet;
import 'voxel_badge.dart';

String formatStargazerDate(int utcMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true).toLocal();
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y.$m.$d';
}

/// Opens the interactive 360° Whale Island stage sheet.
Future<void> showStargazerSheet(BuildContext context, {bool triggerUnlockCeremony = false}) =>
    showWhaleIslandStageSheet(context, triggerUnlockCeremony: triggerUnlockCeremony);

/// Quiet, understated version + star indicator on the Settings Hub's About row.
class StargazerHubPill extends StatelessWidget {
  const StargazerHubPill({super.key, required this.version});

  final String version;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final starColor = dark ? const Color(0xFFEAB308) : const Color(0xFFB45309);
    return Row(
      key: const ValueKey('settings-hub-stargazer-pill'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(AppIcons.favoriteActive, size: 13, color: starColor),
        const SizedBox(width: 5),
        Text(version, style: AppType.tabular(theme.textTheme.bodyMedium!)),
      ],
    );
  }
}

/// Compact 3D Voxel Tag thumbnail for the Keepsake Cabinet row.
class StargazerMedallion extends StatelessWidget {
  const StargazerMedallion({
    super.key,
    this.size = 50,
    required this.lit,
    this.handle = 'STAR',
    this.year = '2026',
  });

  final double size;
  final bool lit;
  final String handle;
  final String year;

  @override
  Widget build(BuildContext context) => VoxelTagView(
    size: size,
    lit: lit,
    yaw: -0.36,
    pitch: 0.14,
    handle: handle,
    year: year,
    showShadow: false,
  );
}

/// Whale Island miniature diorama card perched at the top of `AboutPage`.
///
/// Displays the locally cached static 3D WebP/PNG snapshot whenever available
/// (zero resident WebView/WebGL), or a lightweight DNA-matched miniature scene
/// preview before the person enters 360° inspection for the first time.
class StargazerPlaqueCard extends ConsumerStatefulWidget {
  const StargazerPlaqueCard({super.key});

  @override
  ConsumerState<StargazerPlaqueCard> createState() => _StargazerPlaqueCardState();
}

class _StargazerPlaqueCardState extends ConsumerState<StargazerPlaqueCard> with WidgetsBindingObserver {
  /// Lifecycle: set only when the user taps the card's one-tap Star CTA;
  /// cleared on the first `AppLifecycleState.resumed` check, once verified, or on dispose.
  bool _awaitingGitHubStarReturn = false;
  bool _autoVerifyInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _awaitingGitHubStarReturn = false;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _awaitingGitHubStarReturn) {
      _awaitingGitHubStarReturn = false;
      unawaited(_handleReturnFromGitHub());
    }
  }

  Future<void> _onOneTapStar() async {
    Feel.tap();
    setState(() => _awaitingGitHubStarReturn = true);
    await openStarProject(
      ProviderScope.containerOf(context, listen: false),
      ScaffoldMessenger.maybeOf(context),
    );
  }

  Future<void> _handleReturnFromGitHub() async {
    if (!mounted || _autoVerifyInFlight) return;
    if (ref.read(easterEggProvider).isStargazer) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;

    _autoVerifyInFlight = true;
    try {
      final account = ref.read(workshopAccountProvider);
      if (account.phase != WorkshopAccountPhase.signedIn) {
        final l10n = context.l10n;
        await showGitHubSignInSheet(
          context,
          account: workshopAccountProvider,
          title: l10n.stargazerSignInTitle,
          lead: l10n.stargazerSignInLead,
        );
        if (!mounted || ref.read(workshopAccountProvider).phase != WorkshopAccountPhase.signedIn) return;
      }
      final ok = await ref.read(stargazerVerifyProvider.notifier).verifySignedInAccount();
      if (!mounted) return;
      if (ok) {
        Feel.moment(Haptic.launch, Cue.done);
        await showWhaleIslandStageSheet(context, triggerUnlockCeremony: true);
      }
    } finally {
      _autoVerifyInFlight = false;
    }
  }

  Future<void> _retryVerifyOnCard() async {
    if (_autoVerifyInFlight) return;
    _autoVerifyInFlight = true;
    try {
      Feel.tap();
      final ok = await ref.read(stargazerVerifyProvider.notifier).verifySignedInAccount();
      if (!mounted) return;
      if (ok) {
        Feel.moment(Haptic.launch, Cue.done);
        await showWhaleIslandStageSheet(context, triggerUnlockCeremony: true);
      } else {
        Feel.moment(Haptic.question);
      }
    } finally {
      _autoVerifyInFlight = false;
    }
  }

  Future<void> _syncClaimNumber() async {
    Feel.tap();
    final account = ref.read(workshopAccountProvider);
    if (account.phase != WorkshopAccountPhase.signedIn) {
      final l10n = context.l10n;
      await showGitHubSignInSheet(
        context,
        account: workshopAccountProvider,
        title: l10n.stargazerSignInTitle,
        lead: l10n.stargazerSignInLead,
      );
      if (!mounted || ref.read(workshopAccountProvider).phase != WorkshopAccountPhase.signedIn) return;
    }
    final synced = await ref.read(stargazerVerifyProvider.notifier).syncWhaleIslandClaim();
    if (!mounted) return;
    if (synced) {
      Feel.moment(Haptic.launch, Cue.done);
    } else {
      Feel.moment(Haptic.question);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final english = Localizations.localeOf(context).languageCode != 'zh';

    final egg = ref.watch(easterEggProvider);
    final stargazer = egg.stargazer;
    final account = ref.watch(workshopAccountProvider);
    final verify = ref.watch(stargazerVerifyProvider);
    final signedIn = account.phase == WorkshopAccountPhase.signedIn;
    final signedInLogin = signedIn ? account.login : null;
    final lit = stargazer != null;

    final dna = stargazer?.effectiveDna ?? WhaleIslandDna.previewFor(githubId: signedIn ? account.id : null, login: signedInLogin);
    final dnaHash = stargazer?.effectiveDnaHash ?? dna.dnaHash;
    final previewKey = WhaleIslandPreviewKey(dnaHash: dnaHash, serialNo: stargazer?.serialNo, starLit: lit);
    final cachedPreview = ref.watch(whaleIslandPreviewBytesProvider(previewKey)).value;
    final daysTogether = computeWhaleIslandDaysTogether(egg, ref.read(easterEggClockProvider)());

    final metal = Color(dna.theme.metalArgb);
    final frameGradient = lit
        ? [
            Color.lerp(metal, const Color(0xFFFFF3C4), dark ? 0.35 : 0.25)!.withValues(alpha: dark ? 0.65 : 0.72),
            metal.withValues(alpha: dark ? 0.32 : 0.40),
            scheme.outlineVariant.withValues(alpha: 0.35),
          ]
        : [
            scheme.outlineVariant.withValues(alpha: dark ? 0.55 : 0.65),
            scheme.outlineVariant.withValues(alpha: dark ? 0.25 : 0.35),
          ];

    final surfaceColor = dark ? scheme.surfaceContainerLow : scheme.surfaceContainerLowest;
    final outerShape = Squircle.border(AppShape.xl);
    final innerShape = Squircle.border(AppShape.xl - 1);

    final chips = lit
        ? [
            dna.theme.label(english: english),
            dna.whalePalette.label(english: english),
            l10n.whaleIslandDaysTogether(daysTogether),
          ]
        : [
            dna.theme.label(english: english),
            dna.whalePalette.label(english: english),
            dna.heroProp.label(english: english),
          ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: frameGradient,
          ),
          shape: outerShape,
          shadows: [
            BoxShadow(
              color: (lit ? metal : Colors.black).withValues(alpha: dark ? 0.16 : 0.08),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(1.1),
          child: Material(
            color: surfaceColor,
            shape: innerShape,
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Tappable diorama visual showcase + header area -> opens 360° Whale Island.
                Semantics(
                  button: true,
                  child: InkWell(
                    key: const ValueKey('stargazer-plaque-card'),
                    onTap: () {
                      Feel.tap();
                      unawaited(showWhaleIslandStageSheet(context));
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Visual diorama frame (cached real 3D WebP/PNG or lightweight pure-Flutter scene).
                        SizedBox(
                          height: 120,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (cachedPreview != null)
                                Image.memory(
                                  cachedPreview,
                                  key: const ValueKey('whale-island-cached-preview'),
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                )
                              else
                                _WhaleIslandMiniatureArt(
                                  key: const ValueKey('whale-island-fallback-art'),
                                  dna: dna,
                                  starLit: lit,
                                ),
                              // Subtle vignette so badges remain crisp against any theme or snapshot.
                              const IgnorePointer(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [Color(0x520B1020), Color(0x000B1020), Color(0x6E0B1020)],
                                      stops: [0.0, 0.42, 1.0],
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                top: 12,
                                left: 12,
                                right: 72,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: WhaleIslandPlaqueBadge(
                                    starLit: lit,
                                    serialNo: stargazer?.serialNo,
                                    handle: stargazer?.login,
                                    theme: dna.theme,
                                    compact: true,
                                  ),
                                ),
                              ),
                              Positioned(
                                top: 12,
                                right: 12,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0E1528).withValues(alpha: 0.72),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(AppIcons.web, size: 11.5, color: Color(0xFFE2E8F0)),
                                        const SizedBox(width: 4),
                                        Text(
                                          '360°',
                                          style: AppType.mono(
                                            size: 10.5,
                                            weight: FontWeight.w700,
                                            color: const Color(0xFFF1F5F9),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 12,
                                right: 12,
                                bottom: 10,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        lit
                                            ? (stargazer.serialNo != null
                                                  ? l10n.whaleIslandNumberedTitle(stargazer.serialNo!)
                                                  : l10n.whaleIslandTitle)
                                            : l10n.whaleIslandCardUnlitTitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleSmall?.copyWith(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                          shadows: const [Shadow(color: Colors.black54, blurRadius: 8)],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              lit ? l10n.whaleIslandEnter3d : l10n.whaleIslandPreview3d,
                                              style: theme.textTheme.labelSmall?.copyWith(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(width: 2),
                                            const Icon(AppIcons.disclosure, size: 12, color: Colors.white),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        // Heartfelt metadata & traits.
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 9, 12, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (lit) ...[
                                Text(
                                  stargazer.serialNo != null
                                      ? l10n.whaleIslandCardLitSubtitle(stargazer.serialNo!)
                                      : l10n.whaleIslandCardLitPendingSubtitle,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: scheme.onSurface,
                                    fontWeight: FontWeight.w600,
                                    height: 1.3,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '@${stargazer.login}  ·  ${formatStargazerDate(stargazer.starredAtMs)}',
                                  key: const ValueKey('stargazer-plaque-engraving'),
                                  style: AppType.tabular(
                                    (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12)).copyWith(
                                      color: colors.textTertiary,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ] else ...[
                                Text(
                                  l10n.whaleIslandCardUnlitBody,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 7),
                              Wrap(
                                spacing: 6,
                                runSpacing: 5,
                                children: [
                                  for (final chip in chips)
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        color: scheme.surfaceContainerHighest.withValues(alpha: dark ? 0.55 : 0.72),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 3),
                                        child: Text(
                                          chip,
                                          style: theme.textTheme.labelSmall?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Contextual bottom action bar: one-tap Star CTA (unlit) or Sync Number (lit without serial).
                if (!lit)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (verify.phase == StargazerVerifyPhase.checking) ...[
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  l10n.stargazerChecking(verify.checkedLogin ?? signedInLogin ?? 'GitHub'),
                                  style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                        ] else if (verify.phase == StargazerVerifyPhase.notStarred && verify.checkedLogin != null) ...[
                          _CardInlineNotice(
                            key: const ValueKey('whale-island-card-verify-notice'),
                            bg: colors.warningContainer,
                            fg: colors.onWarningContainer,
                            text: l10n.stargazerNotYetStarred(verify.checkedLogin!),
                          ),
                          const SizedBox(height: 6),
                        ] else if (verify.phase == StargazerVerifyPhase.networkError) ...[
                          _CardInlineNotice(
                            key: const ValueKey('whale-island-card-verify-notice'),
                            bg: colors.dangerContainer,
                            fg: colors.onDangerContainer,
                            text: l10n.stargazerNetworkError,
                          ),
                          const SizedBox(height: 6),
                        ] else if (verify.phase == StargazerVerifyPhase.unconfigured) ...[
                          _CardInlineNotice(
                            key: const ValueKey('whale-island-card-verify-notice'),
                            bg: colors.warningContainer,
                            fg: colors.onWarningContainer,
                            text: l10n.stargazerUnconfigured,
                          ),
                          const SizedBox(height: 6),
                        ] else if (_awaitingGitHubStarReturn) ...[
                          Text(
                            signedIn ? l10n.whaleIslandReturnGuideSignedIn : l10n.whaleIslandReturnGuideSignIn,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelSmall?.copyWith(color: scheme.primary, height: 1.3),
                          ),
                          const SizedBox(height: 6),
                        ],
                        FilledButton.icon(
                          key: const ValueKey('whale-island-card-star-cta'),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            minimumSize: const Size(0, 38),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => unawaited(_onOneTapStar()),
                          icon: const Icon(AppIcons.favoriteActive, size: 15),
                          label: Text(l10n.whaleIslandOneTapStarCta, textAlign: TextAlign.center),
                        ),
                        if (signedIn &&
                            (verify.phase == StargazerVerifyPhase.notStarred ||
                                verify.phase == StargazerVerifyPhase.networkError)) ...[
                          const SizedBox(height: 4),
                          TextButton(
                            key: const ValueKey('whale-island-card-verify-retry'),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              minimumSize: const Size(0, 32),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => unawaited(_retryVerifyOnCard()),
                            child: Text(
                              verify.phase == StargazerVerifyPhase.notStarred
                                  ? l10n.stargazerVerifyAgain
                                  : l10n.whaleIslandVerifyNowSignedIn(signedInLogin!),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                      ],
                    ),
                  )
                else if (stargazer.serialNo == null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (verify.claimError != null) ...[
                          _CardInlineNotice(
                            key: const ValueKey('whale-island-card-sync-error'),
                            bg: colors.warningContainer,
                            fg: colors.onWarningContainer,
                            text: verify.claimError == WhaleIslandClaimError.unauthorized
                                ? l10n.whaleIslandClaimUnauthorized
                                : l10n.whaleIslandClaimSyncError,
                          ),
                          const SizedBox(height: 6),
                        ],
                        OutlinedButton.icon(
                          key: const ValueKey('whale-island-card-sync-claim'),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            minimumSize: const Size(0, 36),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: verify.syncingClaim ? null : () => unawaited(_syncClaimNumber()),
                          icon: verify.syncingClaim
                              ? const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(AppIcons.refresh, size: 15),
                          label: Text(verify.syncingClaim ? l10n.whaleIslandSyncingNumber : l10n.whaleIslandSyncNumber),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Quiet inline status/error notice inside the About card action area.
class _CardInlineNotice extends StatelessWidget {
  const _CardInlineNotice({super.key, required this.bg, required this.fg, required this.text});

  final Color bg;
  final Color fg;
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(color: bg, shape: Squircle.border(AppShape.md)),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: fg, height: 1.35),
      ),
    ),
  );
}

/// Pure-Flutter miniature diorama illustration tailored to the user's [WhaleIslandDna]
/// (zero WebView/WebGL cost while resting on `AboutPage` before the first 3D capture).
class _WhaleIslandMiniatureArt extends StatelessWidget {
  const _WhaleIslandMiniatureArt({
    super.key,
    required this.dna,
    required this.starLit,
  });

  final WhaleIslandDna dna;
  final bool starLit;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _MiniatureDioramaPainter(dna: dna, starLit: starLit),
  );
}

class _MiniatureDioramaPainter extends CustomPainter {
  const _MiniatureDioramaPainter({required this.dna, required this.starLit});

  final WhaleIslandDna dna;
  final bool starLit;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final bg = Color(dna.theme.backdropArgb);
    final ambient = Color(dna.theme.ambientArgb);
    final metal = Color(dna.theme.metalArgb);
    final accent = Color(dna.accentPalette.accentArgb);
    final whaleBody = Color(dna.whalePalette.bodyArgb);
    final whaleBelly = Color(dna.whalePalette.bellyArgb);

    // Rich studio backdrop gradient.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [bg, ambient, Color.lerp(bg, Colors.black, 0.35)!],
        ).createShader(rect),
    );

    // Soft warm studio spotlight behind the cabin plinth.
    final cx = size.width * 0.52;
    final cy = size.height * 0.56;
    final glowRadius = size.shortestSide * 0.85;
    canvas.drawCircle(
      Offset(cx, cy - 8),
      glowRadius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            (starLit ? metal : accent).withValues(alpha: starLit ? 0.34 : 0.22),
            ambient.withValues(alpha: 0.08),
            Colors.transparent,
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(Rect.fromCircle(center: Offset(cx, cy - 8), radius: glowRadius)),
    );

    // Subtle background architectural window matching DNA windowStyle.
    final winCenter = Offset(size.width * 0.30, size.height * 0.44);
    final winPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.lerp(ambient, const Color(0xFFFFF4D6), starLit ? 0.35 : 0.16)!.withValues(alpha: 0.42),
          bg.withValues(alpha: 0.28),
        ],
      ).createShader(Rect.fromCenter(center: winCenter, width: 68, height: 76));
    final winStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = metal.withValues(alpha: 0.45);

    switch (dna.windowStyle) {
      case WhaleIslandWindowStyle.portholeBrass:
        canvas.drawCircle(winCenter, 26, winPaint);
        canvas.drawCircle(winCenter, 26, winStroke);
        canvas.drawCircle(winCenter, 21, winStroke..strokeWidth = 0.8);
      case WhaleIslandWindowStyle.archedFrench:
        final arch = Path()
          ..moveTo(winCenter.dx - 22, winCenter.dy + 26)
          ..lineTo(winCenter.dx - 22, winCenter.dy - 6)
          ..arcToPoint(Offset(winCenter.dx + 22, winCenter.dy - 6), radius: const Radius.circular(22))
          ..lineTo(winCenter.dx + 22, winCenter.dy + 26)
          ..close();
        canvas.drawPath(arch, winPaint);
        canvas.drawPath(arch, winStroke);
      case WhaleIslandWindowStyle.bayLattice:
        final rrect = RRect.fromRectAndRadius(
          Rect.fromCenter(center: winCenter, width: 52, height: 48),
          const Radius.circular(6),
        );
        canvas.drawRRect(rrect, winPaint);
        canvas.drawRRect(rrect, winStroke);
        canvas.drawLine(
          Offset(winCenter.dx, winCenter.dy - 24),
          Offset(winCenter.dx, winCenter.dy + 24),
          winStroke..strokeWidth = 0.9,
        );
    }

    // Isometric museum wood plinth base.
    final plinthTop = Path()
      ..moveTo(cx, cy + 12)
      ..lineTo(cx + 88, cy + 36)
      ..lineTo(cx, cy + 60)
      ..lineTo(cx - 88, cy + 36)
      ..close();
    canvas.drawPath(plinthTop, Paint()..color = Color.lerp(ambient, const Color(0xFF4A3525), 0.55)!.withValues(alpha: 0.72));
    canvas.drawPath(
      plinthTop,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = metal.withValues(alpha: 0.35),
    );

    // Cozy rug oval tinted by accentPalette.
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, cy + 34), width: 96, height: 26),
      Paint()..color = accent.withValues(alpha: 0.42),
    );

    // Plush sleeping whale silhouette colored by whalePalette.
    final whaleCenter = Offset(cx + 4, cy + 17);
    final whaleRect = Rect.fromCenter(center: whaleCenter, width: 62, height: 34);
    canvas.drawOval(whaleRect, Paint()..color = whaleBody);
    // Soft snowy belly crescent.
    canvas.drawOval(
      Rect.fromCenter(center: Offset(whaleCenter.dx - 4, whaleCenter.dy + 8), width: 44, height: 15),
      Paint()..color = whaleBelly.withValues(alpha: 0.92),
    );
    // Cute tail fluke.
    final tail = Path()
      ..moveTo(whaleCenter.dx + 25, whaleCenter.dy + 2)
      ..quadraticBezierTo(whaleCenter.dx + 40, whaleCenter.dy - 12, whaleCenter.dx + 44, whaleCenter.dy - 2)
      ..quadraticBezierTo(whaleCenter.dx + 36, whaleCenter.dy + 6, whaleCenter.dx + 43, whaleCenter.dy + 13)
      ..quadraticBezierTo(whaleCenter.dx + 31, whaleCenter.dy + 12, whaleCenter.dx + 24, whaleCenter.dy + 6)
      ..close();
    canvas.drawPath(tail, Paint()..color = whaleBody);
    // Rosy cheek + sleepy eye arc.
    canvas.drawCircle(
      Offset(whaleCenter.dx - 16, whaleCenter.dy + 3),
      3.5,
      Paint()..color = const Color(0xFFFB7185).withValues(alpha: 0.55),
    );
    canvas.drawArc(
      Rect.fromCenter(center: Offset(whaleCenter.dx - 18, whaleCenter.dy - 2), width: 7, height: 5),
      0.15,
      math.pi - 0.3,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xFF0F172A),
    );

    // Gilded Star halo glimmer in upper-right corner when lit.
    if (starLit) {
      final starPos = Offset(size.width * 0.77, size.height * 0.38);
      canvas.drawCircle(
        starPos,
        18,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0x66FACC15), Color(0x00FACC15)],
          ).createShader(Rect.fromCircle(center: starPos, radius: 18)),
      );
      canvas.drawCircle(starPos, 3.2, Paint()..color = const Color(0xFFFEF08A));
    }
  }

  @override
  bool shouldRepaint(_MiniatureDioramaPainter old) => old.dna != dna || old.starLit != starLit;
}
